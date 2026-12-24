"""Project original upright photos using recovered cameras and mesh visibility.

Torch performs projection/scoring and bilinear sampling on the worker GPU.
Batched CPU mesh rays establish visibility; standalone calls without a mesh
use depth/confidence tests. One photo is resident at a time.
Detail comes from the highest-scoring valid camera alone, to avoid blurring
labels across imperfect camera alignments; only exposure and white balance are
averaged over cameras. Unseen/uncertain texels keep the dense-color fallback.
"""

import logging
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps
from PIL.JpegImagePlugin import JpegImageFile

from diagnostics import timed

log = logging.getLogger("pipeline")


def make_photo_views(
    prepared, originals, images, intrinsics, poses, depths, confs, size, raw_confs=None
):
    """One camera record per photo.

    `confs` are the confidences after MASt3R dropped the pixels that conflict
    with other photos; `raw_confs`, when given, are the ones from before.
    """
    views = []
    for index, (path, original, image, K, pose, depth, confidence) in enumerate(
        zip(prepared, originals, images, intrinsics, poses, depths, confs, strict=True)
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
        if raw_confs is not None:
            views[-1]["raw_confidence"] = np.asarray(
                raw_confs[index], dtype=np.float32
            ).reshape(actual)
    return views


# Texels this close to a silhouette or the picture's edge (as a fraction of the
# inference image's long side) give way to photos that show them head on.
SEAM_FEATHER = 0.02
# A silhouette texel still beats having no photo at all.
SEAM_FLOOR = 0.02
# Relative difference between the mesh and a photo's own depth map: full trust
# up to the first, none from the second. Meshing moves surfaces by less.
DEPTH_AGREE = 0.015
DEPTH_REJECT = 0.03
# Long side, in pixels, of the copy of each photo that carries exposure and
# white balance. Those are blended across photos; finer detail is not.
LOW_BAND_SIDE = 160
# Photos land a pixel or two off (in inference pixels), so a sample this close
# to where a photo measured the floor may well be showing the floor. That only
# matters at the foot of the item, this share of its height: higher up the
# margin would cost every outline seen against the floor its pixels, for
# nothing.
FLOOR_REACH = 2
FLOOR_REACH_HEIGHT = 0.3
# With the item outlined in the photos (outline.py), a photo colours only what
# lies inside its own outline, and less so this close to the outline's edge (as
# a fraction of the inference image's long side).
OUTLINE_FEATHER = 0.008
# A photo is not used for a sample where its colour is this far (0..1, over the
# three channels) from what the photos seeing it agree on, exposure evened out:
# there it shows some other part, through a gap or past an edge the model has
# in a slightly different place, or a reflection. A photo taken in other light
# differs all over, so it must also differ this many times its own typical
# amount.
COLOUR_DISAGREES = 0.3
COLOUR_UNUSUAL = 3.0
# A photo that disagrees on more than this share of what it shares with two or
# more others shows something else altogether (the item after it was turned
# over, or a photo MASt3R placed wrongly) and colours nothing.
PHOTO_DISAGREES = 0.5
# Long side, in pixels, of the photo copies those colours are compared on.
COMPARE_SIDE = 160
CHUNK = 1 << 18


# Phones take photos of 12 or 24 million pixels, and some of 48, 108 or 200
# million. One with more than this is made smaller as it is read: the texture is
# far coarser, and at full size a single photo takes gigabytes.
LARGE_PHOTO = 40_000_000
# The most pixels a photo may have, or a small file could still fill the memory.
# This many can be decoded in full, at 4 bytes each and as many again to turn
# the picture upright.
MAX_PIXELS = 90_000_000
# A JPEG can be decoded straight to a half, a quarter or an eighth of its size,
# so it may be as big as the biggest phone cameras make them.
MAX_JPEG_PIXELS = 210_000_000
# Pillow has a limit of its own, for every format alike, which refuses some of
# those JPEGs. open_upload is what opens the files other people send.
Image.MAX_IMAGE_PIXELS = None


def _reduction(size: tuple[int, int]) -> int:
    """How many times smaller to make each side of a picture of this size."""
    width, height = size
    factor = 1
    while factor < 8 and width * height > LARGE_PHOTO * factor**2:
        factor *= 2
    return factor


def open_upload(path) -> Image.Image:
    """Open an uploaded photo with the decoders for the accepted formats only.

    Pillow otherwise picks any of its decoders from the file's content, whatever
    the file is called. A phone's multi-picture JPEG (MPO) opens as "JPEG"; "MPO"
    is not a name Image.open knows. HEIF is there once pillow-heif is registered.

    Raises DecompressionBombError if the photo has too many pixels to decode. A
    large JPEG opens at a fraction of its size, which is then its `size`.
    """
    formats = ["JPEG", "PNG"]
    if "HEIF" in Image.OPEN:
        formats.append("HEIF")
    source = Image.open(path, formats=formats)
    pixels = source.width * source.height
    # A progressive JPEG is held in memory whole, however small it is decoded.
    shrinks = isinstance(source, JpegImageFile) and "progressive" not in source.info
    if pixels > (MAX_JPEG_PIXELS if shrinks else MAX_PIXELS):
        source.close()
        raise Image.DecompressionBombError(f"The photo has {pixels} pixels")
    factor = _reduction(source.size)
    if factor > 1:
        # Does nothing to a PNG or a HEIC.
        source.draft(None, (source.width // factor, source.height // factor))
    return source


def upright_rgb(source: Image.Image) -> Image.Image:
    """The opened photo as RGB, with its EXIF rotation applied.

    Works on `source` itself where it can: each copy of a large photo takes
    hundreds of megabytes.
    """
    ImageOps.exif_transpose(source, in_place=True)
    return source if source.mode == "RGB" else source.convert("RGB")


def _upright_photo(path, side: int | None = None) -> np.ndarray:
    """RGB pixels with the EXIF rotation applied, at full resolution (a large
    photo: at a fraction of it) or, with `side`, shrunk to that many pixels
    along the long side.

    prepare_images already registered pillow-heif if the upload needs it.
    """
    with open_upload(path) as source:
        if side is not None:
            source.draft("RGB", (2 * side, 2 * side))  # JPEG: decode it small
            photo = upright_rgb(source)
            photo.thumbnail((side, side), Image.Resampling.BOX)
        else:
            factor = _reduction(source.size)  # 1 for a JPEG: it opens small
            photo = upright_rgb(source)
            if factor > 1:
                photo = photo.reduce(factor)
        return np.asarray(photo).copy()


def _upright_size(path) -> tuple[int, int]:
    """(width, height) of _upright_photo(path), without decoding the pixels."""
    with open_upload(path) as source:
        factor = _reduction(source.size)
        width, height = (-(-side // factor) for side in source.size)
        orientation = source.getexif().get(0x0112, 1)
    return (height, width) if orientation in (5, 6, 7, 8) else (width, height)


def _render_depth(scene, view) -> np.ndarray:
    """Depth of the mesh as this camera sees it, on the inference pixel grid.

    Pixels that miss the mesh are infinite.
    """
    import open3d as o3d

    height, width = view["depth"].shape
    pose = np.asarray(view["world_to_camera"], dtype=np.float64)
    rotation, translation = pose[:3, :3], pose[:3, 3]
    xs, ys = np.meshgrid(np.arange(width), np.arange(height))
    pixels = np.stack([xs, ys, np.ones_like(xs)], axis=-1).reshape(-1, 3)
    # Directions keep z = 1 in the camera frame, so the hit distance is depth.
    directions = pixels @ np.linalg.inv(np.asarray(view["K"], dtype=np.float64)).T
    rays = np.concatenate(
        [
            np.broadcast_to(-rotation.T @ translation, directions.shape),
            directions @ rotation,
        ],
        axis=1,
    ).astype(np.float32)
    hit = scene.cast_rays(o3d.core.Tensor(rays))["t_hit"].numpy()
    return hit.reshape(height, width)


def _seam_feather(depth: np.ndarray) -> np.ndarray:
    """0 at silhouettes, depth steps and the picture's edge, rising to 1 inside.

    Cameras are never placed perfectly, so a photo's pixels land a little off
    near its silhouettes: background colour on the item, or one part's colour
    on another. Trusting each photo less there hands those texels to a photo
    that sees them away from an edge.
    """
    from scipy import ndimage

    background = ~np.isfinite(depth)
    near = ndimage.minimum_filter(np.where(background, np.inf, depth), 3)
    far = ndimage.maximum_filter(np.where(background, 0.0, depth), 3)
    edge = background | (far - near > 0.03 * near)
    edge[[0, -1], :] = True
    edge[:, [0, -1]] = True
    distance = ndimage.distance_transform_edt(~edge)
    ramp = np.clip(distance / (SEAM_FEATHER * max(depth.shape)), 0.0, 1.0)
    return (ramp * ramp * (3 - 2 * ramp)).astype(np.float32)


def _outline_trust(mask: np.ndarray) -> np.ndarray:
    """0 outside a photo's outline of the item, rising to 1 just inside it."""
    from scipy import ndimage

    distance = ndimage.distance_transform_edt(np.asarray(mask) >= 0.5)
    return np.clip(
        distance / max(OUTLINE_FEATHER * max(mask.shape), 1.0), 0.0, 1.0
    ).astype(np.float32)


def contradicted(colours, weights):
    """Which photos' colours the other photos contradict, per sample.

    `colours` (photos x samples x 3) is NaN and `weights` (photos x samples) 0
    where a photo does not show a sample. Returns a boolean tensor like
    `weights`. Only samples three or more photos show can be judged: with two,
    there is no telling which one is right.
    """
    import torch

    shown = weights > 0
    judged = shown.sum(dim=0) >= 3
    out = torch.zeros_like(shown)
    if len(colours) < 3 or not judged.any():
        return out
    values = colours[:, judged].clone()
    seen = shown[:, judged]
    # Even out each photo's exposure and white balance against the others'.
    middle = values.nanmedian(dim=0).values
    for photo in range(len(values)):
        if seen[photo].sum() >= 100:
            ratio = middle[seen[photo]] / values[photo, seen[photo]].clamp_min(0.02)
            values[photo] *= ratio.median(dim=0).values.clamp(0.5, 2.0)
    distance = (values - values.nanmedian(dim=0).values).norm(dim=2)
    off = seen & (distance > COLOUR_DISAGREES)
    # Where most photos stray from the middle there is nothing agreed on.
    agreed = 2 * off.sum(dim=0) < seen.sum(dim=0)
    share = (off & agreed).sum(dim=1) / (seen & agreed).sum(dim=1).clamp_min(1)
    for photo in range(len(values)):
        if seen[photo].any():
            usual = distance[photo, seen[photo]].median()
            off[photo] &= distance[photo] > COLOUR_UNUSUAL * usual
    out[:, judged] = off & agreed
    for photo in torch.nonzero(share > PHOTO_DISAGREES)[:, 0].tolist():
        log.info(
            "Photo %d is not used for colour: the others contradict %.0f%% of it",
            photo + 1,
            100 * float(share[photo]),
        )
        out[photo] = shown[photo]
    return out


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
    texel_size=None,
    floor=None,
):
    """Colour surface samples from the photos. Returns (colours, coverage).

    Each sample takes its detail from the one photo that sees it best, so
    labels stay sharp where the cameras do not line up exactly. Exposure and
    white balance differ from photo to photo, so those (the low band of each
    photo) are averaged over every photo that sees the sample; otherwise each
    change of best photo would show as a patch of a different brightness.

    `mesh` (vertices, triangles) gives exact visibility; without it the
    reconstruction's depth and confidence maps decide. `texel_size` is the
    width of one sample on the surface, used to pick a photo resolution that
    does not alias. `floor` is (plane, cut) from the pipeline: the surface the
    item stands on and how far above it still counts as that surface. Samples
    no photo shows keep `fallback`.
    """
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
    if floor is not None:
        floor_normal, floor_offset = tensor(floor[0][:3]), float(floor[0][3])
        cut = float(floor[1])
        foot = FLOOR_REACH_HEIGHT * float((points @ floor_normal + floor_offset).max())
    base = tensor(fallback)
    count = len(points)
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

    def camera(view):
        """This view's projection, shared by both passes."""
        width, height = view["size"]
        K, pose = tensor(view["K"]), tensor(view["world_to_camera"])
        # Original->prepared->inference resizes compose to this scale. The
        # prepared image and original have identical upright image content.
        scale = tensor([width, height]) / tensor(view["resized_size"])
        return K, pose[:3, :3], pose[:3, 3], scale, tensor(view["crop_offset"])

    def to_photo(uv, scale, offset):
        return (uv + offset + 0.5) * scale - 0.5

    # ---- Pass 1: how well does each photo see each sample? ----------------
    weights = torch.zeros((len(views), count), device=device)
    opacities = torch.zeros((len(views), count), device=device)
    prepared = []
    for view_index, view in enumerate(views):
        view = dict(view, size=_upright_size(view["path"]))
        width, height = view["size"]
        K, rotation, translation, scale, offset = camera(view)
        depth = tensor(view["depth"])[None, None]
        confidence = tensor(view["confidence"])[None, None]
        dh, dw = depth.shape[-2:]
        camera_center = -rotation.T @ translation
        visible = feather = foreground = None
        if visibility_scene is not None:
            # A single batched CPU ray query per camera replaces coarse learned
            # depth/confidence masks. Scoring and colour sampling stay on CUDA.
            pose = np.asarray(view["world_to_camera"])
            visible = torch.as_tensor(
                mesh_visibility(
                    visibility_scene,
                    positions,
                    -pose[:3, :3].T @ pose[:3, 3],
                    visibility_tolerance,
                ),
                device=device,
            )
            rendered = _render_depth(visibility_scene, view)
            feather = tensor(_seam_feather(rendered))[None, None]
            foreground = tensor(np.isfinite(rendered))[None, None]
        outlined = None
        if "mask" in view:
            outlined = tensor(_outline_trust(view["mask"]))[None, None]
        floor_seen = None
        if floor is not None and visibility_scene is not None:
            # A camera looking steeply down a side sees the floor just past
            # its lower edge at nearly the same depth, and floor shows between
            # thin parts. Where the photo itself measured floor, it does not
            # show the item.
            ys, xs = torch.meshgrid(
                torch.arange(dh, device=device, dtype=torch.float32),
                torch.arange(dw, device=device, dtype=torch.float32),
                indexing="ij",
            )
            rays = torch.stack([xs, ys, torch.ones_like(xs)], dim=-1).reshape(-1, 3)
            rays = rays @ torch.linalg.inv(K).T * depth.reshape(-1, 1)
            height_seen = ((rays - translation) @ rotation) @ floor_normal
            floor_seen = (
                (
                    (height_seen + floor_offset < cut)
                    & (depth.reshape(-1) > 0)
                    & (confidence.reshape(-1) > 1.5)
                )
                .float()
                .reshape(1, 1, dh, dw)
            )
            floor_near = F.max_pool2d(floor_seen, 2 * FLOOR_REACH + 1, 1, FLOOR_REACH)
        footprints = []
        for start in range(0, count, CHUNK):
            stop = min(start + CHUNK, count)
            xyz = points[start:stop]
            in_camera = xyz @ rotation.T + translation
            z = in_camera[:, 2]
            uv = (in_camera @ K.T)[:, :2] / z.clamp_min(1e-8)[:, None]
            direction = camera_center - xyz
            distance2 = direction.square().sum(dim=1).clamp_min(1e-8)
            cosine = (normal[start:stop] * F.normalize(direction, dim=1)).sum(dim=1)
            photo_uv = to_photo(uv, scale, offset)
            # Reject background, hidden surfaces and grazing angles.
            valid = (
                (z > 0)
                & (uv[:, 0] >= 0)
                & (uv[:, 0] <= dw - 1)
                & (uv[:, 1] >= 0)
                & (uv[:, 1] <= dh - 1)
                & (cosine > 0.2)
                & (photo_uv[:, 0] >= 0)
                & (photo_uv[:, 0] <= width - 1)
                & (photo_uv[:, 1] >= 0)
                & (photo_uv[:, 1] <= height - 1)
            )
            if visible is None:
                # Interpolate the low-resolution maps instead of stamping their
                # pixel grid into the full-resolution photo texture. Keep the
                # nearest-depth check too: interpolation must not reveal an
                # occluded surface at a foreground/background discontinuity.
                observed_depth = sample(depth, uv)[:, 0]
                nearest_depth = sample(depth, uv, "nearest")[:, 0]
                observed_conf = sample(confidence, uv)[:, 0]
                valid &= (
                    (observed_depth > 0)
                    & (observed_conf > 1.5)
                    & ((z - observed_depth).abs() <= observed_depth * 0.02)
                    & ((z - nearest_depth).abs() <= nearest_depth * 0.02)
                )
                # Fade marginal projections into the fallback rather than
                # switching abruptly at the confidence/depth thresholds.
                depth_error = (z - observed_depth).abs() / observed_depth.clamp_min(
                    1e-8
                )
                opacity = torch.minimum(
                    ((0.02 - depth_error) / 0.01).clamp(0, 1),
                    ((observed_conf - 1.5) / 1.0).clamp(0, 1),
                )
                opacity = opacity.square() * (3 - 2 * opacity)
                trust = opacity
            else:
                valid &= visible[start:stop]
                opacity = torch.ones_like(z)
                trust = SEAM_FLOOR + (1 - SEAM_FLOOR) * sample(feather, uv)[:, 0]
                # Where this photo's own depth is confident that the surface
                # lies elsewhere, the mesh is misplaced for it and the pixel
                # shows something else (often the floor behind a bulge).
                observed_depth = sample(depth, uv)[:, 0]
                nearest_depth = sample(depth, uv, "nearest")[:, 0]
                error = torch.minimum(
                    (z - observed_depth).abs() / observed_depth.clamp_min(1e-8),
                    (z - nearest_depth).abs() / nearest_depth.clamp_min(1e-8),
                )
                known = (sample(confidence, uv)[:, 0] > 1.5) & (observed_depth > 0)
                agrees = ((DEPTH_REJECT - error) / (DEPTH_REJECT - DEPTH_AGREE)).clamp(
                    0, 1
                )
                trust = trust * torch.where(known, agrees, torch.ones_like(z))
                if floor_seen is not None:
                    rise = xyz @ floor_normal + floor_offset
                    on_floor = sample(floor_seen, uv, "nearest")[:, 0] > 0
                    by_floor = sample(floor_near, uv, "nearest")[:, 0] > 0
                    on_floor |= by_floor & (rise < foot)
                    above = rise > 1.5 * cut
                    trust = torch.where(on_floor & above, torch.zeros_like(z), trust)
            if outlined is not None:
                trust = trust * sample(outlined, uv)[:, 0]
            opacity = torch.where(valid & torch.isfinite(opacity), opacity, 0)
            # Prefer front-facing, well-resolved views. Compare projected pixel
            # density across cameras, rather than confidence's arbitrary scale.
            pixels_per_area = (K[0, 0] * scale[0]) * (K[1, 1] * scale[1]) / distance2
            weight = cosine.clamp_min(0).square() * pixels_per_area * trust
            weight = torch.where(valid & torch.isfinite(weight), weight, 0)
            weights[view_index, start:stop] = weight
            opacities[view_index, start:stop] = opacity
            if texel_size is not None and bool(valid.any()):
                footprints.append((texel_size * pixels_per_area.sqrt())[valid])
        # Photo pixels under one texel, for the samples this photo colours.
        step = 1
        if footprints:
            step = int(torch.cat(footprints).median().floor().clamp(1, 8).item())
        prepared.append((view, step, foreground))

    # ---- Do the photos agree on the colours? ------------------------------
    if len(views) >= 3:
        shades = torch.full((len(views), count, 3), float("nan"), device=device)
        for view_index, (view, _step, _foreground) in enumerate(prepared):
            chosen = torch.nonzero(weights[view_index] > 0)[:, 0]
            if not len(chosen):
                continue
            K, rotation, translation, scale, offset = camera(view)
            photo = tensor(_upright_photo(view["path"], COMPARE_SIDE)) / 255
            photo = photo.permute(2, 0, 1)[None]
            shrink = tensor(photo.shape[:1:-1]) / tensor(view["size"])
            for start in range(0, len(chosen), CHUNK):
                index = chosen[start : start + CHUNK]
                in_camera = points[index] @ rotation.T + translation
                uv = (in_camera @ K.T)[:, :2] / in_camera[:, 2:].clamp_min(1e-8)
                photo_uv = to_photo(uv, scale, offset)
                shades[view_index, index] = sample(
                    photo, (photo_uv + 0.5) * shrink - 0.5
                )
        weights[contradicted(shades, weights)] = 0
        del shades
    best_weight, best_view = weights.max(dim=0)
    best_opacity = opacities.gather(0, best_view[None])[0]
    total = weights.sum(dim=0)
    covered = best_weight > 0

    # ---- Pass 2: read the colours, one photo in memory at a time ----------
    kernel = torch.exp(-0.5 * (torch.arange(-4, 5, device=device) / 2.0) ** 2)
    kernel = (kernel / kernel.sum())[None, None]

    def blur(image):
        channels = image.shape[1]
        across = F.pad(image, (4, 4, 0, 0), mode="replicate")
        across = F.conv2d(
            across, kernel[:, :, None].repeat(channels, 1, 1, 1), groups=channels
        )
        down = F.pad(across, (0, 0, 4, 4), mode="replicate")
        return F.conv2d(
            down, kernel[:, :, :, None].repeat(channels, 1, 1, 1), groups=channels
        )

    sharp = base.clone()
    low_best = torch.zeros_like(base)
    low_mix = torch.zeros_like(base)
    for view_index, (view, step, foreground) in enumerate(prepared):
        chosen = torch.nonzero(weights[view_index] > 0)[:, 0]
        if len(chosen):
            photo = tensor(_upright_photo(view["path"])).permute(2, 0, 1)[None] / 255
            height, width = photo.shape[-2:]
            K, rotation, translation, scale, offset = camera(view)
            shrink = min(1.0, LOW_BAND_SIDE / max(height, width))
            small_size = (max(1, round(height * shrink)), max(1, round(width * shrink)))
            small = F.adaptive_avg_pool2d(photo, small_size)
            low = blur(small)
            if foreground is not None:
                # Average the item's own pixels only, so the floor around it
                # does not tint its edges.
                sy, sx = height / small_size[0], width / small_size[1]
                ys, xs = torch.meshgrid(
                    (torch.arange(small_size[0], device=device) + 0.5) * sy - 0.5,
                    (torch.arange(small_size[1], device=device) + 0.5) * sx - 0.5,
                    indexing="ij",
                )
                at = (torch.stack([xs, ys], dim=-1).reshape(-1, 2) + 0.5) / scale
                inside = sample(foreground, at - 0.5 - offset).T.reshape(
                    1, 1, *small_size
                )
                amount = blur(inside)
                low = torch.where(
                    amount > 0.05, blur(small * inside) / amount.clamp_min(1e-6), low
                )
            if step > 1:
                # Average the photo pixels that fall inside one texel; reading
                # single pixels from a much finer photo would alias.
                photo = F.avg_pool2d(
                    photo[..., : height // step * step, : width // step * step], step
                )
            for start in range(0, len(chosen), CHUNK):
                index = chosen[start : start + CHUNK]
                in_camera = points[index] @ rotation.T + translation
                uv = (in_camera @ K.T)[:, :2] / in_camera[:, 2:].clamp_min(1e-8)
                photo_uv = to_photo(uv, scale, offset)
                colour = sample(photo, (photo_uv + 0.5) / step - 0.5)
                smooth = sample(low, (photo_uv + 0.5) * shrink - 0.5)
                share = weights[view_index, index] / total[index]
                low_mix[index] += share[:, None] * smooth
                mine = best_view[index] == view_index
                sharp[index[mine]] = colour[mine]
                low_best[index[mine]] = smooth[mine]
            del photo, small, low
        report(93 + (view_index + 1) // len(views))
    # Detail from the best photo, exposure shared by all that see the sample.
    colour = (sharp + (low_mix - low_best)).clamp(0, 1)
    output = torch.where(
        covered[:, None],
        colour * best_opacity[:, None] + base * (1 - best_opacity[:, None]),
        base,
    )
    coverage = float(covered.float().mean().item())
    log.info(
        "Original-photo texture coverage: %.1f%% of surface texels (%s)",
        coverage * 100,
        device,
    )
    return output.cpu().numpy(), coverage


def photographed_faces(vertices, triangles, views) -> np.ndarray:
    """Boolean per triangle: does at least one photo show it?

    Uses the same tests as project_photos, at each triangle's centre.
    """
    import open3d as o3d

    vertices = np.asarray(vertices, dtype=np.float64)
    corners = vertices[np.asarray(triangles)]
    centres = corners.mean(axis=1)
    normals = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
    normals /= np.maximum(np.linalg.norm(normals, axis=1, keepdims=True), 1e-12)
    scene = o3d.t.geometry.RaycastingScene()
    scene.add_triangles(
        o3d.core.Tensor(vertices.astype(np.float32)),
        o3d.core.Tensor(np.asarray(triangles, dtype=np.uint32)),
    )
    tolerance = max(float(np.linalg.norm(np.ptp(vertices, axis=0))) * 1e-4, 1e-7)
    seen = np.zeros(len(centres), dtype=bool)
    for view in views:
        pose = np.asarray(view["world_to_camera"], dtype=np.float64)
        rotation, translation = pose[:3, :3], pose[:3, 3]
        centre = -rotation.T @ translation
        in_camera = centres @ rotation.T + translation
        z = in_camera[:, 2]
        uv = (in_camera @ np.asarray(view["K"], dtype=np.float64).T)[:, :2]
        uv /= np.maximum(z, 1e-8)[:, None]
        towards = centre - centres
        towards /= np.maximum(np.linalg.norm(towards, axis=1, keepdims=True), 1e-12)
        height, width = view["depth"].shape
        seen |= (
            (z > 0)
            & (uv[:, 0] >= 0)
            & (uv[:, 0] <= width - 1)
            & (uv[:, 1] >= 0)
            & (uv[:, 1] <= height - 1)
            & ((normals * towards).sum(axis=1) > 0.2)
            & mesh_visibility(scene, centres, centre, tolerance)
        )
    return seen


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
