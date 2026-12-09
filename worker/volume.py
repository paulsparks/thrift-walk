"""Surface from the cameras' depth maps: keep what no photo saw through.

Every photo comes with a depth map. Along each of its pixels the space in
front of the depth it measured is empty, a thin shell around that depth is
surface, and whatever lies behind is unknown. That evidence is gathered from
all photos on a grid of cells. Cells that photos saw through are outside,
cells near measured surfaces take the averaged signed distance to them, and
cells no photo could see into count as solid. The zero level of the grid is
then a closed surface: measured where a photo saw it, and a plain cap where
none did (the underside, the inside).

Compared with fitting a smooth surface to the merged points, this uses what
the cameras saw *through*. Gaps between thin parts stay open, the space under
an item on legs is cleared, and stray points hanging off silhouettes are cut
away by the photos that look past them.
"""

from __future__ import annotations

import logging

import numpy as np

from diagnostics import timed

log = logging.getLogger("pipeline")

# Photos never agree exactly on where a surface is. Measurements within this
# many cells of each other are averaged into one surface; further apart they
# count as different surfaces. Thin parts come out about this thick.
TRUNCATION_CELLS = 3.0
# A pixel this much further away (relative to depth) than a neighbour lies
# behind a silhouette. Depth there is smeared between the two surfaces, so
# such pixels only vouch for the empty space in front of the nearer one.
EDGE_STEP = 0.03
MIN_CONFIDENCE = 1.5
# Softens the grid before the surface is read off it, in cells.
SMOOTHING_CELLS = 0.7
# A photo that sees through more than this share of what the other photos
# measured (or 2.5 times the typical share) is badly placed or looked at thin
# parts edge on. Its say on what is empty counts for less.
DOUBT_LIMIT = 0.06
DOUBTED_WEIGHT = 0.5
SAMPLES_PER_PHOTO = 20_000
CHUNK = 1 << 21


def _prepare(view, tensor):
    """Depth maps and camera of one photo, as tensors."""
    import torch
    import torch.nn.functional as F

    def nearest_of(usable):
        # Unusable pixels must not look like a near surface to their neighbours.
        far = torch.where(usable, depth, torch.full_like(depth, float("inf")))
        near = -F.max_pool2d(-far, 3, stride=1, padding=1)
        return torch.where(torch.isfinite(near), near, torch.zeros_like(far))

    depth = tensor(view["depth"])[None, None]
    confidence = tensor(view["confidence"])[None, None]
    valid = torch.isfinite(depth) & (depth > 0)
    known = valid & (confidence > MIN_CONFIDENCE)
    nearest = nearest_of(known)
    # MASt3R zeroes the confidence of a pixel whose point lies in front of
    # what a surer photo measured, by any margin. Such a pixel is no surface,
    # but the photo did see about that far.
    reach = nearest_of(known | (valid & (confidence == 0)))
    depth = torch.where(known, depth, torch.zeros_like(depth))
    # The near side of a silhouette is a real surface, however thin the part.
    edge = (depth > nearest * (1 + EDGE_STEP)).float()
    pose = tensor(view["world_to_camera"])
    return {
        "depth": depth,
        "known": known,
        "measured": known.float(),
        "nearest": nearest,
        "reach": reach,
        "edge": edge,
        "K": tensor(view["K"]),
        "rotation": pose[:3, :3],
        "translation": pose[:3, 3],
    }


def _project(world, view, tensor):
    """Depth of each point in this photo, whether it is in frame, and where."""
    height, width = view["depth"].shape[-2:]
    camera = world @ view["rotation"].T + view["translation"]
    z = camera[:, 2]
    uv = (camera @ view["K"].T)[:, :2] / z.clamp_min(1e-8)[:, None]
    inside = (
        (z > 0)
        & (uv[:, 0] >= 0)
        & (uv[:, 0] <= width - 1)
        & (uv[:, 1] >= 0)
        & (uv[:, 1] <= height - 1)
    )
    grid = ((uv + 0.5) * tensor([2 / width, 2 / height]) - 1)[None, None]
    return z, inside, grid


def _lookup(image, grid, mode="nearest"):
    import torch.nn.functional as F

    return F.grid_sample(
        image, grid, mode=mode, padding_mode="zeros", align_corners=False
    )[0, 0, 0]


def _measured(view, to_grid, low, high, floor, margin):
    """World points this photo measured cleanly inside the box."""
    import torch

    depth = view["depth"]
    height, width = depth.shape[-2:]
    ys, xs = torch.meshgrid(
        torch.arange(height, device=depth.device, dtype=torch.float32),
        torch.arange(width, device=depth.device, dtype=torch.float32),
        indexing="ij",
    )
    rays = torch.stack([xs, ys, torch.ones_like(xs)], dim=-1).reshape(-1, 3)
    camera = (rays @ torch.linalg.inv(view["K"]).T) * depth.reshape(-1, 1)
    world = (camera - view["translation"]) @ view["rotation"]
    local = world @ to_grid.T
    keep = view["known"].reshape(-1) & (view["edge"].reshape(-1) == 0)
    keep &= ((local >= low) & (local <= high)).all(dim=1)
    if floor is not None:
        keep &= local[:, 2] > floor + margin
    world = world[keep]
    return world[:: max(1, len(world) // SAMPLES_PER_PHOTO)]


def photo_weights(prepared, measured, truncation, tensor) -> list[float]:
    """How much each photo's view of empty space counts.

    A photo is doubted when it sees through much of what the others measured.
    """
    import torch

    doubt = torch.zeros(len(prepared))
    for j, view in enumerate(prepared):
        rates = []
        for i, points in enumerate(measured):
            if i == j or len(points) < 100:
                continue
            z, inside, grid = _project(points, view, tensor)
            near = _lookup(view["nearest"], grid)
            through = inside & (near > 0) & (z < near - truncation)
            rates.append(through.float().mean())
        if rates:
            doubt[j] = torch.stack(rates).mean()
    limit = max(DOUBT_LIMIT, 2.5 * float(doubt.median()))
    weights = [1.0 if value <= limit else DOUBTED_WEIGHT for value in doubt.tolist()]
    doubted = [index + 1 for index, weight in enumerate(weights) if weight < 1]
    log.info(
        "Share of the other photos' surfaces each photo sees through: %s; "
        "doubted photos: %s",
        " ".join(f"{value:.3f}" for value in doubt.tolist()),
        doubted or "none",
    )
    return weights


def _smooth(field, sigma):
    """Gaussian blur of a 3D grid."""
    import torch
    import torch.nn.functional as F

    radius = int(np.ceil(3 * sigma))
    kernel = torch.exp(
        -0.5 * (torch.arange(-radius, radius + 1, device=field.device) / sigma) ** 2
    )
    kernel = kernel / kernel.sum()
    field = field[None, None]
    for axis in range(3):
        shape = [1, 1, 1, 1, 1]
        shape[2 + axis] = -1
        padding = [0, 0, 0, 0, 0, 0]
        padding[2 * (2 - axis)] = padding[2 * (2 - axis) + 1] = radius
        field = F.conv3d(F.pad(field, padding, mode="replicate"), kernel.view(shape))
    return field[0, 0]


@timed("carve_surface", cuda=True)
def carve_field(
    views,
    frame: np.ndarray,
    low: np.ndarray,
    high: np.ndarray,
    cell: float,
    device: str = "cpu",
    floor: float | None = None,
) -> tuple[np.ndarray, np.ndarray]:
    """Signed distance grid for the box `low`..`high`, in units of truncation.

    `frame` (3x3) has the grid's axes as rows, so a world point p sits at
    `frame @ p` in grid coordinates; `low` and `high` are in those coordinates.
    With `floor`, everything below that height on the last axis is outside.
    Returns (field, origin): field[i, j, k] belongs to the cell centred at
    `origin + (i, j, k) * cell`. Positive is outside; the outermost cells
    always are, so the zero level is closed.
    """
    import torch
    import torch.nn.functional as F

    def tensor(value):
        return torch.as_tensor(
            np.asarray(value, dtype=np.float32), dtype=torch.float32, device=device
        )

    pad = 2
    origin = np.asarray(low, dtype=np.float64) - pad * cell
    shape = [
        int(n)
        for n in np.ceil((np.asarray(high) - origin) / cell).astype(int) + pad + 1
    ]
    count = int(np.prod(shape))
    truncation = TRUNCATION_CELLS * cell
    to_grid = tensor(frame)  # rows are the grid's axes

    prepared = [_prepare(view, tensor) for view in views]
    measured = [
        _measured(view, to_grid, tensor(low), tensor(high), floor, truncation)
        for view in prepared
    ]
    weights = photo_weights(prepared, measured, truncation, tensor)

    total = torch.zeros(count, device=device)  # signed distances near surfaces
    shells = torch.zeros(count, device=device)  # photos that measured one nearby
    votes = torch.zeros(count, device=device)  # photos that saw through the cell
    hints = torch.zeros(count, device=device)  # ... judging by dropped pixels
    base = tensor(origin)
    for view, weight in zip(prepared, weights, strict=True):
        for start in range(0, count, CHUNK):
            index = torch.arange(start, min(start + CHUNK, count), device=device)
            ijk = torch.stack(
                [
                    index // (shape[1] * shape[2]),
                    (index // shape[2]) % shape[1],
                    index % shape[2],
                ],
                dim=1,
            )
            z, inside, grid = _project((base + ijk * cell) @ to_grid, view, tensor)
            near = _lookup(view["nearest"], grid)
            smooth = _lookup(view["depth"], grid, "bilinear")
            # In front of everything nearby: empty, whatever the pixel is.
            empty = inside & (near > 0) & (z < near - truncation)
            # Close to a cleanly measured surface: the signed distance to it.
            # Depth between pixels is a blend, which means nothing where one
            # of the four pixels has none: blending with those put scraps of
            # surface in mid-air beside silhouettes.
            signed = (smooth - z) / truncation
            shell = (
                inside
                & ~empty
                & (_lookup(view["edge"], grid) == 0)
                & (_lookup(view["measured"], grid, "bilinear") > 0.999)
                & (signed > -1)
            )
            # Past pixels MASt3R dropped: a weaker sign of empty space.
            reach = _lookup(view["reach"], grid)
            hint = inside & ~empty & (reach > 0) & (z < reach - truncation)
            votes[index] += weight * empty.float()
            hints[index] += weight * hint.float()
            total[index] += signed.clamp(-1, 1) * shell.float()
            shells[index] += shell.float()
    # Where photos measured a surface, it takes at least as many to say the
    # spot is empty; where none did, one photo seeing through is enough, even
    # one going by pixels MASt3R dropped. Without those, a bit of space that
    # only such pixels look through stays behind as a strand beside the item.
    outside = ((votes >= 2) & (votes >= shells)) | (
        (votes + hints >= 1) & (shells == 0)
    )
    field = torch.where(
        outside,
        torch.ones_like(total),
        torch.where(shells > 0, total / shells.clamp_min(1), -torch.ones_like(total)),
    ).reshape(shape)
    # A stray vote or two drills pinholes into flat faces. Growing the solid
    # by a cell and shrinking it again closes them and changes little else.
    grown = -F.max_pool3d(-field[None, None], 3, stride=1, padding=1)
    field = F.max_pool3d(grown, 3, stride=1, padding=1)[0, 0]
    if SMOOTHING_CELLS > 0:
        field = _smooth(field, SMOOTHING_CELLS)
    if floor is not None:
        layers = origin[2] + torch.arange(shape[2], device=device) * cell
        below = (floor - layers) / truncation  # positive under the floor
        field = torch.maximum(field, below.clamp(-1, 1)[None, None, :])
    field[[0, -1], :, :] = 1
    field[:, [0, -1], :] = 1
    field[:, :, [0, -1]] = 1
    return field.cpu().numpy(), origin


def extract_surface(
    field: np.ndarray, origin: np.ndarray, cell: float, frame: np.ndarray
) -> tuple[np.ndarray, np.ndarray]:
    """Triangles of the zero level, in world coordinates, facing outwards."""
    import open3d as o3d

    mesh = o3d.t.geometry.TriangleMesh.create_isosurfaces(
        o3d.core.Tensor(np.ascontiguousarray(field, dtype=np.float32)), [0.0]
    )
    if len(mesh.vertex.positions) == 0:
        return np.empty((0, 3)), np.empty((0, 3), dtype=np.int64)
    # Open3D indexes the volume (depth, height, width) and reports x along the
    # last axis.
    vertices = mesh.vertex.positions.numpy().astype(np.float64)[:, ::-1]
    triangles = mesh.triangle.indices.numpy().astype(np.int64)
    world = (origin + vertices * cell) @ frame
    corners = world[triangles]
    volume = np.einsum(
        "ij,ij->i", corners[:, 0], np.cross(corners[:, 1], corners[:, 2])
    ).sum()
    if volume < 0:
        triangles = triangles[:, ::-1]
    return world, triangles
